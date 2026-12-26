-- A review kept in its project's catalogue, so it travels with the project.
-- reviews/NAME/candidate is an ordinary branch, which anyone can edit, run
-- and rename. comparisons has the exact inputs, a file for each comparison,
-- and record the answers. A file named by a hash keeps one joined input.
--
-- The candidate starts from the target and the source together. It then
-- follows both, whatever bytes a person chooses, and keeps every input of
-- the review reachable. Nothing here changes the target until publish.
--
-- start or resume. Then prepare, load the comparison that pending names for
-- planning, ask Source and settle. To judge, look. Then for every comparison
-- load, ask Source and judged. publish takes only what was judged.
global folder buffer 255 byte

-- The candidate's revision that load reads and publish offers.
global checked buffer 80 byte

-- The candidate's files with their icons, as a build takes them.
global whole buffer byte

-- The comparison in sys.review, and which of them checked has settled.
global loaded int

global planning bool
global passed buffer record.ROUNDS bool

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

-- Save a file of the catalogue whatever it held. Only this review does.
fn store c ref std.fs.Session, leaf str, bytes str -> std.fs.Result = {
  use std.fs
  let path = inside leaf
  let old = fs.open c path fs.READ (fs.any ())
  if old.status != fs.Ok && old.status != fs.Missing then return old
  if old.status == fs.Ok then { let _ = fs.close c old.file 0 { } }
  project.saved c path (if old.status == fs.Ok then old.info.revision else fs.any ()) bytes
}

-- Save the answers. Another copy of the record can only lose answers,
-- which are then asked again.
fn keep c ref std.fs.Session -> std.fs.Status = {
  if decisions.len > record.DECISIONS then return stop "record" std.fs.Full
  (store c "/record" (record.write ())).status
}

-- Open a review that was started, here or on another computer.
fn resume c ref std.fs.Session, id str -> std.fs.Status = {
  let known = name id
  if known != std.fs.Ok then return known
  trim passed
  record.start { }
  var set = buffer byte
  let status = project.alone c (inside "/record") (ref set)
  if status != std.fs.Ok then return status
  let f = try file set 0
  if !record.read set[f.bytes.start..f.bytes.end] then return stop "record" std.fs.Damaged
  comparisons c
}

-- Read every comparison. Two computers can have made the same one, which
-- counts once.
fn comparisons c ref std.fs.Session -> std.fs.Status = {
  use std.fs
  let held = fs.open c (inside "/comparisons") fs.READ (fs.any ())
  if held.status == fs.Missing then return fs.Ok
  if held.status != fs.Ok then return stop "comparisons" held.status
  let list = fs.list c held.file
  var status = list.status
  while status == fs.Ok {
    let row = fs.next c list.file
    if row.status == fs.End then break
    status = row.status
    if status != fs.Ok then break
    let size = try decode int row.info.descriptor[8..16]
    var set = buffer byte
    status = if size < 0 || size > record.COMPARISON then fs.Damaged else project.copied c row.file "" size (ref set)
    let _ = fs.close c row.file 0 { }
    if status != fs.Ok then break
    let f = try file set 0
    let known = record.compared set[f.bytes.start..f.bytes.end]
    if let one = known then {
      let i = alike one
      if i >= 0 then record.rounds[i].planned = record.rounds[i].planned || one.planned else if record.rounds.len == record.ROUNDS then status = fs.Full else push record.rounds one
    } else status = fs.Damaged
  }
  if list.status == fs.Ok then { let _ = fs.close c list.file 0 { } }
  let _ = fs.close c held.file 0 { }
  if status == fs.Ok then fs.Ok else stop "comparisons" status
}

-- A comparison's name, which its plan does not change.
fn called r record.Round -> arr 32 byte = {
  var bare = r
  bare.planned = false
  sha256 (record.comparison bare)
}

fn alike r record.Round -> int = {
  let id = called r
  for i in 0..record.rounds.len { if same (called record.rounds[i]) id then return i }
  -1
}

-- A comparison waits again while the candidate lacks its source, as when
-- two computers each made a candidate and the record names one of them.
fn waiting c ref std.fs.Session, mine str -> std.fs.Status = {
  for i in 0..record.rounds.len {
    let source = side (ref record.rounds[i]) SOURCE
    let known, has = std.fs.common c mine source
    if known != std.fs.Ok then return stop "candidate" known
    if !same has source then record.rounds[i].planned = false
  }
  std.fs.Ok
}

-- The comparison whose plan the candidate still waits for, or -1.
fn pending -> int = {
  for i in 0..record.rounds.len { if !record.rounds[i].planned then return i }
  -1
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
  var leaf = buffer byte
  put (ref leaf) "/"
  hex (ref leaf) (sha256 bytes)
  let made = (project.saved c (inside leaf) (fs.any ()) bytes).status
  if made == fs.Occupied then fs.Ok else made
}

fn side r ref record.Round, i int -> buffer byte = {
  var out = buffer byte
  put (ref out) r.sides[i].bytes[0..r.sides[i].size]
  out
}

-- Name a new review of what a target branch should take. Occupied means
-- that the name has one. Nothing is saved before prepare.
fn start c ref std.fs.Session, id str, target std.fs.FileRef -> std.fs.Status = {
  use std.fs
  let there = resume c id
  if there != fs.Ok && there != fs.Missing then return there
  if record.rounds.len > 0 then return fs.Occupied
  record.start target
  fs.Ok
}

-- Make the next comparison and give the candidate what it needs. source is
-- the revision under review and counts for the first comparison alone. A
-- later one compares the candidate with what the target became, so a
-- conflict keeps the person's bytes. End means that the target already has
-- the source, or is as a comparison found it.
--
-- After a loss of power this and settle find what is there and do the
-- rest. What a person saved on the candidate meanwhile belongs in the
-- plan, so the waiting comparison is made again with it. When look says
-- Busy, a comparison waits for its plan again.
fn prepare c ref std.fs.Session, root ref std.fs.Root, source str -> std.fs.Status = {
  use std.fs
  for _ in 0..4 {
    var candidate = record.current.candidate
    if candidate.file == 0 && record.rounds.len > 0 then {
      let first = ref record.rounds[0]
      let both = joined (side first TARGET) (side first SOURCE)
      let there = fs.open c (inside "/candidate") fs.READ (fs.any ())
      if there.status == fs.Ok then { let _ = fs.close c there.file 0 { } }
      let made = if there.status == fs.Missing then project.saved c (inside "/candidate") (fs.any ()) both else there
      if made.status != fs.Ok then return stop "candidate" made.status
      candidate = fs.FileRef { made.info.filesystem, made.info.file }
    }
    var tips = arr 2 fs.Revision
    for k in 0..2 {
      let file = if k == 0 then record.current.target.file else candidate.file
      if file == 0 then continue
      let status, one = showing root file
      if status != fs.Ok then return stop (if k == 0 then "target" else "candidate") status
      tips[k] = one
    }
    let i = pending ()
    var next = buffer byte
    if i >= 0 then {
      next = side (ref record.rounds[i]) SOURCE
      let known, has = fs.common c tips[1] next
      if known != fs.Ok then return stop "candidate" known
      let joins = !same has next
      if !joins || same tips[1] (side (ref record.rounds[i]) TARGET) then {
        if joins then {
          let grown = select_more c candidate tips[1] (joined tips[1] next)
          if grown == fs.Conflict then continue
          if grown != fs.Ok then return stop "candidate" grown
        }
        if record.current.candidate.file != 0 then return fs.Ok
        record.current.candidate = candidate
        return keep c
      }
    } else if record.rounds.len == 0 then put (ref next) source else {
      if seen tips[0] then return fs.End
      put (ref next) tips[0]
    }
    let compared = compare c root i tips[if record.rounds.len == 0 then 0 else 1] next
    if compared != fs.Ok then return compared
  }
  stop "candidate" fs.Busy
}

-- Whether some comparison had the review's target at this revision.
fn seen main str -> bool = {
  for i in 0..record.rounds.len {
    let r = ref record.rounds[i]
    let k = if r.first then TARGET else SOURCE
    if same r.sides[k].bytes[0..r.sides[k].size] main then return true
  }
  false
}

-- Add a comparison, or give one that waits for its plan a newer target.
-- Everything it needs is read first, so one that cannot be made leaves the
-- review as it was. The record comes first, since saving it makes the folder
-- that the inputs go in.
fn compare c ref std.fs.Session, root ref std.fs.Root, at_ int, target str, source str -> std.fs.Status = {
  use std.fs
  let known, base = fs.common c target source
  if known != fs.Ok then return stop "base" known
  if base.len <= 8 then return stop "base" fs.Missing
  let first = if at_ < 0 then record.rounds.len == 0 else record.rounds[at_].first
  if first && same base source then return fs.End
  if at_ < 0 && record.rounds.len == record.ROUNDS then return stop "comparisons" fs.Full
  var r = record.Round { first = first }
  r.sides[BASE] = record.named base
  r.sides[TARGET] = record.named target
  r.sides[SOURCE] = record.named source
  if first then {
    let kept = keep c
    if kept != fs.Ok then return kept
  }
  for i in 0..4 {
    let pinned = pin c (if i == CANDIDATE then joined target source else side (ref r) i)
    if pinned != fs.Ok then return stop "inputs" pinned
  }
  let read = view root r true
  if read != fs.Ok then return read
  var old = buffer byte
  if at_ < 0 then push record.rounds r else {
    old = noted record.rounds[at_]
    record.rounds[at_] = r
  }
  let made = mark c (if at_ < 0 then record.rounds.len - 1 else at_)
  if made != fs.Ok || at_ < 0 || same old (noted r) then return made
  let there = fs.open c (inside old) fs.READ (fs.any ())
  let gone = if there.status == fs.Ok then fs.delete c there.file (project.request ()) else there
  if there.status == fs.Ok then { let _ = fs.close c there.file 0 { } }
  if gone.status == fs.Ok || gone.status == fs.Missing then fs.Ok else stop "comparisons" gone.status
}

fn noted r record.Round -> buffer byte = {
  var leaf = buffer byte
  put (ref leaf) "/comparisons/"
  hex (ref leaf) (called r)
  leaf
}

fn mark c ref std.fs.Session, i int -> std.fs.Status = {
  let made = (store c (noted record.rounds[i]) (record.comparison record.rounds[i])).status
  if made == std.fs.Ok then std.fs.Ok else stop "comparisons" made
}

-- Make a branch select more, if it still selects what the caller saw. The
-- filesystem refuses a revision that would lose one of its saves.
fn select_more c ref std.fs.Session, entry std.fs.FileRef, was str, bytes str -> std.fs.Status = (std.fs.publish c entry (sha256 was) bytes (project.request ())).status

-- Take the candidate as it is now, for load and publish.
fn look c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  trim checked
  trim passed
  let status, now = showing root record.current.candidate.file
  if status != fs.Ok then return stop "candidate" status
  let known = waiting c now
  if known != fs.Ok then return known
  if pending () >= 0 then return stop "comparisons" fs.Busy
  let pinned = pin c now
  if pinned != fs.Ok then return stop "candidate" pinned
  for b in now { push checked b }
  for _ in record.rounds { push passed false }
  fs.Ok
}

-- Give sys.review one comparison to ask about. Planning leaves out the
-- candidate. Otherwise every comparison is judged against the same one.
fn load root ref std.fs.Root, i int, plan bool -> std.fs.Status = {
  if !plan && checked.len == 0 then return stop "candidate" std.fs.Invalid
  loaded = i
  planning = plan
  view root record.rounds[i] plan
}

fn view root ref std.fs.Root, r record.Round, plan bool -> std.fs.Status = {
  use std.fs
  reset ()
  for i in 0..5 {
    if i > SOURCE && plan then break
    let what = if i == BASE then "base" else if i == TARGET then "target" else if i == SOURCE then "source" else "candidate"
    let digest = if i > SOURCE then sha256 checked else sha256 r.sides[i].bytes[0..r.sides[i].size]
    let status, grant = fs.exact root digest
    if status != fs.Ok then return stop what status
    var s = try grant
    var set = buffer byte
    let read = project.read s (i > CANDIDATE) (ref set)
    if read != fs.Ok then return read
    if i <= CANDIDATE then give i set else {
      trim whole
      put (ref whole) set
    }
  }
  fs.Ok
}

-- Write the plan that Source just made for the waiting comparison.
fn settle c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let i = pending ()
  if i < 0 then return fs.Ok
  if outcome != Planned || !planning || loaded != i then return stop "plan" fs.Invalid
  let here, mine = fs.branch root record.current.candidate.file
  if here != fs.Ok then return stop "candidate" here
  let one, ours = fs.exact root (sha256 (side (ref record.rounds[i]) TARGET))
  if one != fs.Ok then return stop "target" one
  let two, theirs = fs.exact root (sha256 (side (ref record.rounds[i]) SOURCE))
  if two != fs.Ok then return stop "source" two
  var work = try mine
  var target = try ours
  var source = try theirs
  var plan = buffer byte
  put (ref plan) planned
  let written = project.write work plan target source
  if written != fs.Ok then return written
  record.rounds[i].planned = true
  mark c i
}

-- Note that the loaded comparison has no question left for this candidate.
-- True once none has.
fn judged -> bool = {
  if !planning && loaded < passed.len && ready () then passed[loaded] = true
  for p in passed { if !p then return false }
  passed.len > 0 && passed.len == record.rounds.len
}

-- Make the target select the candidate that was judged, if the target still
-- is what a comparison read. Conflict means that it moved. Asking again
-- after a lost answer finds the target already there.
fn publish c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  var open = passed.len == 0 || passed.len != record.rounds.len
  for p in passed { if !p then open = true }
  if open then return stop "questions" fs.Invalid
  let there, now = showing root record.current.target.file
  if there != fs.Ok then return stop "target" there
  var next = buffer byte
  put (ref next) checked
  let known, both = fs.common c now next
  if known != fs.Ok then return stop "candidate" known
  if same both next then return fs.Ok
  if !seen now then return fs.Conflict
  select_more c record.current.target now next
}
