-- A review kept in its project's catalogue, so it travels with the project.
-- reviews/NAME/candidate is an ordinary branch, which anyone can edit, run
-- and rename, and record is what sys.review.record says. A file named by a
-- hash keeps one joined input.
--
-- What is asked comes from the target as it is now, the source and the
-- candidate, so a change of either side that the candidate lacks is always
-- a question. So is a person's own code when a name in it has a second
-- answer on any of them. The record adds the answers, and the joins. They
-- alone still know a meaning that is gone from all three, and what the
-- target took back.
--
-- start or resume. Then while prepare says Ok, ask Source with wanted and
-- settle. To judge, look, then for each of count () load, ask Source and
-- judged. publish takes only what was judged. To give a question to one
-- side, take it, ask Source with wanted for as long as retake says Ok,
-- settle, and look again. When something stops, project.stopped names it.
global folder buffer 255 byte

-- The candidate's revision that load reads and publish offers, and the
-- target's that it was compared with.
global checked buffer 80 byte

global main buffer 80 byte

-- The comparison in sys.review, and which of them checked has settled.
global loaded int

const COMPARISONS int = 17

global passed buffer COMPARISONS bool

-- What the plan in sys.review is for. Giving one question to a side in a
-- candidate that people have edited takes the plan with the other side,
-- the plan with this one, and then what differs between them merged into
-- the candidate. Over merges again where the candidate's own text for that
-- question is in the way.
type Planning = enum#byte Nothing#0 | Joining#1 | Other#2 | This#3 | Merge#4 | Over#5 | Taken#6

global planning Planning
global chosen Choice

-- When project.stopped names a file, the side that has it: a person settles
-- two versions there. BASE is what two revisions share, which nobody edits.
global stopped_in int

-- What the next request picks for the source.
global wanted Picks

global later Picks
global plans buffer byte
global half int

fn inside leaf str -> buffer byte = {
  var path = buffer byte
  put (ref path) folder
  put (ref path) leaf
  path
}

fn hex out ref buffer byte, id arr 32 byte = {
  for b in id {
    push out "0123456789abcdef"[int b / 16]
    push out "0123456789abcdef"[int b % 16]
  }
}

-- Say which input stopped the review.
fn stop what str, status std.fs.Status -> std.fs.Status = { project.refuse what status }

fn showing root ref std.fs.Root, file int -> std.fs.Status, std.fs.Revision = {
  let status, grant = std.fs.branch root file
  if status != std.fs.Ok then return status, buffer 80 byte
  var s = try grant
  let read, bytes = std.fs.revision s
  return read, bytes
}

-- One folder of the catalogue holds a review, so its name is one word.
fn name id str -> std.fs.Status = {
  if id.len == 0 || id.len > 64 then return stop "name" std.fs.Invalid
  for b in id { if b == 47 then return stop "name" std.fs.Invalid }
  trim folder
  for b in "reviews/" { push folder b }
  for b in id { push folder b }
  std.fs.Ok
}

-- Save the record whatever it held. Another copy of it can lose answers,
-- which are then asked again, and joins.
fn keep c ref std.fs.Session -> std.fs.Status = {
  use std.fs
  if decisions.len > record.DECISIONS then return stop "record" fs.Full
  let path = inside "/record"
  let old = fs.open c path fs.READ (fs.any ())
  if old.status == fs.Ok then {
    let _ = fs.close c old.file 0 { }
  } else if old.status != fs.Missing then return stop "record" old.status
  let made = (project.saved c path (if old.status == fs.Ok then old.info.revision else fs.any ()) (record.write ())).status
  if made == fs.Ok then fs.Ok else stop "record" made
}

-- Open a review that was started, here or on another computer.
fn resume c ref std.fs.Session, id str -> std.fs.Status = {
  use std.fs
  forget ()
  unchecked ()
  record.start { } ""
  let known = name id
  if known != fs.Ok then return known
  var set = buffer byte
  let status = project.alone c (inside "/record") (ref set)
  if status != fs.Ok then return status
  let f = try file set 0
  if record.read set[f.bytes.start..f.bytes.end] then fs.Ok else stop "record" fs.Damaged
}

-- Name a new review of what a target branch should take. Occupied means
-- that the name has one. Nothing is saved before prepare.
fn start c ref std.fs.Session, id str, target std.fs.FileRef, source str -> std.fs.Status = {
  use std.fs
  let there = resume c id
  if there != fs.Ok && there != fs.Missing then return there
  if record.joins.len > 0 || record.current.candidate.file != 0 then return fs.Occupied
  if !record.revision source then return stop "source" fs.Invalid
  record.start target source
  fs.Ok
}

fn unchecked = {
  trim checked
  trim main
  trim passed
  afresh ()
  planning = Nothing
}

-- The saves of both revisions, which the filesystem reduces.
fn joined a str, b str -> buffer byte = {
  var out = buffer byte
  put (ref out) a
  put (ref out) b[8..b.len]
  out
}

-- An exact view finds one save by itself. A joined revision needs an entry
-- that names it.
fn pin c ref std.fs.Session, bytes str -> std.fs.Status = {
  use std.fs
  if bytes.len <= 32 then return fs.Ok
  let made = (project.saved c (pinned bytes) (fs.any ()) bytes).status
  if made == fs.Occupied then fs.Ok else made
}

fn pinned bytes str -> buffer byte = {
  var leaf = buffer byte
  put (ref leaf) "/"
  hex (ref leaf) (sha256 bytes)
  inside leaf
}

-- What pin saved, as the filesystem reduced it.
fn reduced c ref std.fs.Session, root ref std.fs.Root, bytes str -> std.fs.Status, buffer 80 byte = {
  use std.fs
  if bytes.len <= 32 then {
    var one = buffer 80 byte
    for b in bytes { push one b }
    return fs.Ok, one
  }
  let entry = fs.open c (pinned bytes) fs.READ (fs.any ())
  if entry.status != fs.Ok then return entry.status, buffer 80 byte
  let _ = fs.close c entry.file 0 { }
  return showing root entry.info.file
}

-- Whether a revision has every save of another.
fn has c ref std.fs.Session, all str, part str -> std.fs.Status, bool = {
  let status, both = std.fs.common c all part
  return status, same both part
}

-- Sets that were replaced leave their bytes behind. Past this, view reads all
-- of its sets again.
const ROOM int = 2 * project.BYTES

-- The shared revision that top was read from.
global rooted Hash

-- Give sys.review a target, a source and what they share, and checked too
-- when judging. Everything is read here, so an input that is missing or has
-- two versions of a file stops a review before the candidate changes. In a
-- join after the first, mine, the candidate is what takes something in.
-- A set that is this revision already is not read again.
fn view c ref std.fs.Session, root ref std.fs.Root, target str, source str, mine bool, judging bool -> std.fs.Status = {
  use std.fs
  forget ()
  comparison = 0
  let later = judging && loaded > 0
  if revisions.len > ROOM then {
    for side in 0..4 { drop side }
    trim revisions
  }
  if !judging then drop CANDIDATE
  let known, base = fs.common c target source
  if known != fs.Ok then return stop "base" known
  if base.len <= 8 then return stop "base" fs.Missing
  for i in 0..4 {
    if i > SOURCE && !judging then break
    let side = if i == TARGET && mine then CANDIDATE else if i == SOURCE && !same source (record.bytes record.current.source) then TARGET else i
    let what = if side == BASE then "base" else if side == TARGET then "target" else if side == SOURCE then "source" else "candidate"
    var bytes = buffer byte
    if i == BASE then put (ref bytes) base else if i == TARGET then put (ref bytes) target else if i == SOURCE then put (ref bytes) source else put (ref bytes) checked
    let name = sha256 bytes
    if same origins[i] name && (i != BASE || later || same rooted name) then continue
    let pinned = pin c bytes
    if pinned != fs.Ok then return stop what pinned
    let status, grant = fs.exact root name
    if status != fs.Ok then return stop what status
    var s = try grant
    stopped_in = side
    if i == BASE && !later then {
      var folder = project.root s
      if folder.len > 0 then push folder 47
      if !same folder top then reset ()
      trim top
      for b in folder { push top b }
      rooted = name
    }
    let read = project.read s i
    if read != fs.Ok then return read
    origins[i] = name
  }
  fs.Ok
}

-- Read the target and the candidate as they are now, and say what the
-- candidate has to take in next. The first join makes it from the target
-- and the source. A later one takes in what the target became. End means
-- that nothing is left, or that the target already has it all.
fn wants c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status, record.Join = {
  use std.fs
  unchecked ()
  let none = record.Join { }
  let source = record.bytes record.current.source
  let there, now = showing root record.current.target.file
  if there != fs.Ok then return stop "target" there, none
  for b in now { push main b }
  if record.current.candidate.file == 0 then {
    let known, all = has c now source
    if known != fs.Ok then return stop "source" known, none
    if all then return fs.End, none
    return fs.Ok, record.Join { true, record.named now, record.named source }
  }
  let here, mine = showing root record.current.candidate.file
  if here != fs.Ok then return stop "candidate" here, none
  let one, over = has c now mine
  let two, current = has c mine now
  let three, all = has c mine source
  let bad = if one != fs.Ok then one else if two != fs.Ok then two else three
  if bad != fs.Ok then return stop "candidate" bad, none
  if over && all then return fs.End, none
  for b in mine { push checked b }
  if current && all then return fs.End, none
  return fs.Ok, record.Join { false, record.named mine, record.named (if current then source else now) }
}

-- Whether the candidate has what the last join takes in, which it follows
-- before the plan is written.
fn begun c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status, bool = {
  use std.fs
  if record.current.candidate.file == 0 then {
    let entry = fs.open c (inside "/candidate") fs.READ (fs.any ())
    if entry.status == fs.Missing then return fs.Ok, false
    if entry.status == fs.Ok then { let _ = fs.close c entry.file 0 { } }
    return entry.status, true
  }
  let status, now = showing root record.current.candidate.file
  if status != fs.Ok then return status, false
  return has c now (record.bytes record.joins[record.joins.len - 1].took)
}

-- Load the next join for a plan, in which a conflict keeps the person's
-- bytes. End means that nothing is left to take in.
--
-- The join is saved before the candidate has it, and only once everything
-- it needs could be read. After a loss of power this loads the same one if
-- the candidate follows it. If not, nothing was written, and the target may
-- have moved because this one could not be planned.
-- Saving the record makes the folder that the inputs go in.
-- Together they can have more saves than a branch can name.
fn prepare c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  unchecked ()
  var j = record.Join { }
  if record.current.waiting then {
    let status, there = begun c root
    if status != fs.Ok then return stop "candidate" status
    if !there then record.drop_last ()
  }
  if record.current.waiting then j = record.joins[record.joins.len - 1] else {
    let status, next = wants c root
    unchecked ()
    if status != fs.Ok then return status
    if record.joins.len == record.JOINS then return stop "joins" fs.Full
    j = next
    let kept = if j.first then keep c else fs.Ok
    if kept != fs.Ok then return kept
  }
  let read = view c root (record.bytes j.had) (record.bytes j.took) (!j.first) false
  if read != fs.Ok then return read
  let fits = pin c (joined (record.bytes j.had) (record.bytes j.took))
  if fits != fs.Ok then return stop "candidate" fits
  planning = Joining
  wanted = Picks { }
  if record.current.waiting then return fs.Ok
  push record.joins j
  record.current.waiting = true
  keep c
}

-- Take the candidate and the target as they are now, for load and publish.
-- Busy means that prepare has something to do first, and End that the
-- target has everything. Once the record has no room for a join, this takes
-- the target as the last one did, so that every question can be settled
-- before a new review goes on. publish then answers Conflict.
fn look c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  forget ()
  unchecked ()
  if record.current.waiting || record.current.candidate.file == 0 then return stop "candidate" fs.Busy
  let status, _ = wants c root
  if status == fs.Ok && record.joins.len < record.JOINS then {
    unchecked ()
    return stop "candidate" fs.Busy
  }
  if status == fs.Ok then {
    let known, had = fs.common c main checked
    if known != fs.Ok then return stop "target" known
    trim main
    for b in had { push main b }
  } else if status != fs.End || checked.len == 0 then return status
  for _ in 0..count () { push passed false }
  loaded = -1
  fs.Ok
}

-- The comparisons that a candidate is judged by. The first is of the target
-- and the source, and asks everything. The others are its joins, newest
-- first, and ask what sys.review.comparison says. Several can ask about one
-- caller. The question then has one key, and one answer settles it.
fn count -> int = 1 + record.joins.len

-- Give sys.review one comparison to ask about. Each needs the answers of
-- those before it, so the first time through they go in order.
fn load c ref std.fs.Session, root ref std.fs.Root, i int -> std.fs.Status = {
  if checked.len == 0 || i < 0 || i >= passed.len || i > answered then return stop "candidate" std.fs.Invalid
  planning = Nothing
  loaded = i
  var j = record.Join { had = record.named main, took = record.current.source }
  if i > 0 then j = record.joins[record.joins.len - i]
  let read = view c root (record.bytes j.had) (record.bytes j.took) (i > 0 && !j.first) true
  comparison = i
  read
}

-- Note whether the loaded comparison has a question left. True once none
-- has. Call it again after an answer.
fn judged -> bool = {
  if planning == Nothing && loaded >= 0 && loaded < passed.len then passed[loaded] = ready ()
  for p in passed { if !p then return false }
  passed.len > 0
}

-- Give a question of the first comparison to the target or the source.
-- Only a conflict has a side to take. The answer stands once the candidate
-- has that side's text, so look again before publish. The caller keeps the
-- record then, since settle only saves one for a join.
fn take item Item, choice Choice -> std.fs.Status = {
  if planning != Nothing || checked.len == 0 || loaded != 0 || choice == Accepted || item.kind != Conflict && item.kind != Whole then return stop "choice" std.fs.Invalid
  decide item (if choice == Source then Target else Source)
  wanted = picks ()
  decide item choice
  later = picks ()
  trim plans
  trim passed
  chosen = choice
  planning = Other
  std.fs.Ok
}

-- Load what Source has to answer next with wanted. End means that settle
-- can write the plan. Invalid means that the side has nothing to give, as
-- for a whole file that only the candidate made unreadable: the plans go by
-- definition, and a person edits that file.
fn retake c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  if planning == Taken then return fs.End
  if planning == Nothing || planning == Joining || planning != Other && outcome != Planned then return stop "plan" fs.Invalid
  if planning == Over then {
    wanted = conflicts ()
    planning = Taken
    return if wanted.keys.len == 0 then fs.End else fs.Ok
  }
  if planning != Other then {
    put (ref plans) planned
    if planning == Merge && same plans[0..half] plans[half..plans.len] then {
      planning = Nothing
      return stop "choice" fs.Invalid
    }
    if planning == This then half = plans.len
    if planning == This then wanted = later else wanted = Picks { }
  }
  let read = view c root main (record.bytes record.current.source) false (planning == Merge)
  if read != fs.Ok then return read
  if planning == Merge then {
    give BASE plans[0..half]
    give SOURCE plans[half..plans.len]
    drop TARGET
    sets[TARGET] = sets[CANDIDATE]
    sets[CANDIDATE] = Span { }
    origins[CANDIDATE] = arr 32 byte
  }
  planning = if planning == Other then This else if planning == This then Merge else Over
  fs.Ok
}

-- Make a branch select more, if it still selects what the caller saw. The
-- filesystem refuses a revision that would lose one of its saves.
fn select_more c ref std.fs.Session, entry std.fs.FileRef, was str, bytes str -> std.fs.Status = (std.fs.publish c entry (sha256 was) bytes (project.request ())).status

-- Write the plan that Source just made, for a join or for the side that
-- take gave a question to. What a person saved since then stays, and what
-- it lacks is asked about. Conflict means that a person saved or renamed a
-- file during this, or has two versions of it. Prepare again after either.
fn settle c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let joining = planning == Joining
  if outcome != Planned || !joining && planning != Taken then return stop "plan" fs.Invalid
  let last = if joining then record.joins[record.joins.len - 1] else record.Join { }
  let had = if joining then record.bytes last.had else record.bytes (record.named checked)
  let took = if joining then record.bytes last.took else if chosen == Target then record.bytes (record.named main) else record.bytes record.current.source
  if joining then {
    let status = follow c root had took
    if status != fs.Ok then return status
  }
  let here, mine = fs.branch root record.current.candidate.file
  if here != fs.Ok then return stop "candidate" here
  var start = buffer byte
  if joining then put (ref start) (joined had took) else put (ref start) had
  let kept, both_sides = reduced c root start
  if kept != fs.Ok then return stop "candidate" kept
  let all, untouched = fs.exact root (sha256 both_sides)
  if all != fs.Ok then return stop "candidate" all
  var work = try mine
  var both = try untouched
  give CANDIDATE planned
  let written = project.write work both root
  stopped_in = CANDIDATE
  unchecked ()
  forget ()
  if written != fs.Ok || !joining then return written
  record.current.waiting = false
  if last.first then trim record.joins
  keep c
}

-- Make the candidate follow a join. One that is there already was made
-- before power went.
fn follow c ref std.fs.Session, root ref std.fs.Root, had str, took str -> std.fs.Status = {
  use std.fs
  if record.current.candidate.file == 0 then {
    var made = project.saved c (inside "/candidate") (fs.any ()) (joined had took)
    if made.status == fs.Occupied then {
      made = fs.open c (inside "/candidate") fs.READ (fs.any ())
      if made.status == fs.Ok then { let _ = fs.close c made.file 0 { } }
    }
    if made.status != fs.Ok then return stop "candidate" made.status
    record.current.candidate = fs.FileRef { made.info.filesystem, made.info.file }
  }
  for _ in 0..4 {
    let status, now = showing root record.current.candidate.file
    if status != fs.Ok then return stop "candidate" status
    let one, ours = has c now had
    let two, theirs = has c now took
    if one != fs.Ok || two != fs.Ok then return stop "candidate" fs.Missing
    if ours && theirs then return fs.Ok
    let more = if ours then joined now took else joined now had
    let grown = select_more c record.current.candidate now more
    if grown != fs.Ok && grown != fs.Conflict then return stop "candidate" grown
  }
  stop "candidate" fs.Busy
}

-- Make the target select the candidate that was judged, if the target still
-- is what it was judged against. Conflict means that it moved, and prepare
-- has something to do. Asking again after a lost answer finds the target
-- already there.
-- The target has what these joins would ask about.
fn publish c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  if !judged () then return stop "questions" fs.Invalid
  let there, now = showing root record.current.target.file
  if there != fs.Ok then return stop "target" there
  var next = buffer byte
  put (ref next) checked
  let known, all = has c now next
  if known != fs.Ok then return stop "candidate" known
  if !all then {
    if !same now main then return fs.Conflict
    let done = select_more c record.current.target now next
    if done != fs.Ok then return done
  }
  trim record.joins
  unchecked ()
  let _ = keep c
  fs.Ok
}
